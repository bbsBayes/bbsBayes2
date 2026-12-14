// This is a Stan implementation of the slope model that shares information among strata on the intercepts and slopes
// Spatial


// function compute_E allows for efficient vectorization of the likelihood
// without saving n_counts*4 parameters (E, ste_)

functions {
  vector compute_E(
      int fixed_year,
      vector strata,
      vector beta,
      array[] int strat_tr,
      array[] int year_tr,
      vector yeareffect_flat,
      array[] int strat_year_idx,
      real eta, array[] int first_year_tr,
      real sdste, vector ste_raw, array[] int site_tr,
      real sdobs, vector obs_raw, array[] int observer_tr,
      int use_pois, real sdnoise, vector noise_raw) {
    int n = size(strat_tr);
    vector[n] noise_effect;

    if (use_pois) {
      noise_effect = sdnoise * noise_raw;
    } else {
      noise_effect = rep_vector(0, n);
    }

    return strata[strat_tr]
           + rows_dot_product(beta[strat_tr],(to_vector(year_tr) - fixed_year))
           + yeareffect_flat[strat_year_idx]
           + eta * to_vector(first_year_tr)
           + sdste * ste_raw[site_tr]
           + sdobs * obs_raw[observer_tr]
           + noise_effect;
  }
}


data {
  int<lower=1> n_sites;
  int<lower=1> n_strata;
  int<lower=1> n_counts;
  int<lower=1> n_years;
  int<lower=1> fixed_year;
  int<lower=0,upper=1> use_likelihood; // if set to 0, then generates predictions from the priors
  int<lower=0,upper=1> predict_counts; // if set to 1, then generates predictions for each observation

  array[n_counts] int<lower=0> count;              // count observations
  array[n_counts] int<lower=1> strat;               // strata indicators
  array[n_counts] int<lower=1> year; // year index
  array[n_counts] int<lower=1> site; // site index
  array[n_counts] int<lower=0> first_year; // first year index
  array[n_counts] int<lower=1> observer;              // observer indicators

  int<lower=1> n_observers;// number of observers

  // array data to estimate annual indices using only observer-site combinations that are in each stratum
  array[n_strata] int<lower=0> n_obs_sites_strata; // number of observer-site combinations in each stratum
  int<lower=0> max_n_obs_sites_strata; //largest value of n_obs_sites_strata
  array[n_strata,max_n_obs_sites_strata] int ste_mat; //matrix identifying which sites are in each stratum
  array[n_strata,max_n_obs_sites_strata] int obs_mat; //matrix identifying which sites are in each stratum
  // above are effectively ragged arrays, but filled with 0 values so that Stan will accept it as data
  // but throws an error if an incorrect strata-site combination is called

  array[n_strata] real non_zero_weight; //proportion of the sites included - scaling factor

  //data for spatial iCAR among strata
  int<lower=1> n_edges;
  array [n_edges] int<lower=1, upper=n_strata> node1;  // node1[i] adjacent to node2[i]
  array [n_edges] int<lower=1, upper=n_strata> node2;  // and node1[i] < node2[i]
  real<lower=0> scaling_factor;

  // Extra Poisson variance options
  int<lower=0,upper=1> heavy_tailed; //indicator if extra poisson variance should be t-distributed or normal (yes = 1, no = 0 and therefore normal)
  int<lower=0,upper=1> calc_nu; //indicator if nu should be calculated (yes = 1, no = 0)
  int<lower=0,upper=1> use_pois; //indicator if count variation should be based on over-dispersed Poisson (if ==1) or Negative binomial (if == 0)

  // loo or CV calculations
  int<lower=0,upper=1> calc_log_lik; //indicator if log_lik should be calculated (log_lik for all obs to support loo = 1, no log-lik = 0)
  int<lower=0,upper=1> calc_CV; //indicator if CV should be calculated (CrossValidation = 1, no CV = 0)
  // CV folds - if calc_CV == 1 then the following values define the training and test sets
  int<lower=1, upper=n_counts> n_train; //
  int<lower=1, upper=n_counts> n_test; //
  array[n_train] int<lower=1, upper=n_counts> train; // indices of counts to include in train data
  array[n_test] int<lower=1, upper=n_counts> test; // indices of counts to include in test data

  // This approach to CV only works if all observers and routes are included in each training-fold
  // So, CV folds must be nested within observers and routes
  // Could implement leave future observation style CV within observers and routes if indexing was done carefully

}

transformed data {
   //These statements split the data into training and testing sets for cross-validation
   // if calc_CV == 0 (and so no CV is required), then n_train = n_count and all data are included in the training set
   // in that case, n_test = 1, but all values of xxx_te are ignored for the remainder of the model
     array[n_train] int count_tr = count[train];
     array[n_train] int strat_tr = strat[train];
     array[n_train] int year_tr = year[train];
     array[n_train] int site_tr = site[train];
     array[n_train] int first_year_tr = first_year[train];
     array[n_train] int observer_tr = observer[train];

     array[n_test] int count_te = count[test];
     array[n_test] int strat_te = strat[test];
     array[n_test] int year_te = year[test];
     array[n_test] int site_te = site[test];
     array[n_test] int first_year_te = first_year[test];
     array[n_test] int observer_te = observer[test];
     int obs_type = sum(obs_mat[1,]); // evaluates to 0 if prepare_data(..., assume_observer_variation_log_normal == TRUE)


     // supporting the vectorization of the main likelihood statement
     array[n_train] int<lower=1, upper=n_strata*n_years> strat_year_idx;

      for (i in 1:n_train) {
        strat_year_idx[i] = (year_tr[i] - 1) * n_strata + strat_tr[i];
        }




}


parameters {
  vector[n_train*use_pois] noise_raw;             // over-dispersion if use_pois == 1

  sum_to_zero_vector[n_strata] strata_raw; // strata intercepts
  real STRATA; // hyperparameter intercepts

  real eta; //first-year effect

  array[n_strata] sum_to_zero_vector[n_years] yeareffect_raw; // year effects within each strata

  sum_to_zero_vector[n_observers] obs_raw;    // observer effects
  sum_to_zero_vector[n_sites] ste_raw;   // site (route) effects
  real<lower=0> sdnoise;    // sd of over-dispersion, if use_pois == 1
  real<lower=0> sdobs;    // sd of observer effects
  real<lower=0> sdste;    // sd of site (route) effects
  real<lower=0> sdstrata;    // sd of intercepts among strata
  real<lower=0> sdbeta;    // sd of slope coefficients among strata
  array[n_strata] real<lower=0> sdyear;    // sd of year effects
  real<lower=3> nu; // df of t-distribution, if calc_nu == 1, > 3 so that it has a finite mean, variance, kurtosis

  sum_to_zero_vector[n_strata] beta_raw;//strata level slopes non-centered;
  real BETA; //hyperparameter slope
}

transformed parameters {
  vector[n_strata] beta;         // spatial effect slopes (0-centered deviation from continental mean slope B)
  matrix[n_strata,n_years] yeareffect;
  real<lower=0> phi; //transformed sdnoise if use_pois == 0 (and therefore Negative Binomial)
  vector[n_strata] strata;
  real<lower=0> sdbeta_scaled = sdbeta/sqrt(scaling_factor);
  real<lower=0> sdstrata_scaled = sdstrata/sqrt(scaling_factor);

  strata = (sdstrata_scaled*strata_raw) + STRATA;



  if(use_pois){
    phi = 0;
  }else{
    phi = inv_square(sdnoise); //as recommended to avoid prior that places most prior mass at very high overdispersion by https://github.com/stan-dev/stan/wiki/Prior-Choice-Recommendations
  }


    beta = (sdbeta_scaled * beta_raw) + BETA;


for(s in 1:n_strata){
    yeareffect[s,] = to_row_vector(sdyear[s]*yeareffect_raw[s,]);

}

  }



model {
  nu ~ gamma(2,0.1); // prior on df for t-distribution of heavy tailed site-effects from https://github.com/stan-dev/stan/wiki/Prior-Choice-Recommendations#prior-for-degrees-of-freedom-in-students-t-distribution
  if(use_pois){
    if(heavy_tailed){
    if(calc_nu){
      noise_raw ~ student_t(nu,0,1);//student_t(nu,0,1); //normal tailed extra Poisson log-normal variance
   }else{
      noise_raw ~ student_t(3,0,1);//student_t(nu,0,1); //normal tailed extra Poisson log-normal variance
    }
   }else{
    noise_raw ~ std_normal();//student_t(nu,0,1); //normal tailed extra Poisson log-normal variance
    }
  }
  if(use_pois){
  sdnoise ~ student_t(3,0,1); //prior on scale of extra Poisson log-normal variance or inverse sqrt(phi) for negative binomial
  }else{
  sdnoise ~ student_t(3,0,1); //prior on scale of extra Poisson log-normal variance or inverse sqrt(phi) for negative binomial
  }
  sdobs ~ normal(0,0.3); // informative prior on scale of observer effects - suggests observer variation larger than 3-4-fold differences is unlikely
  sdste ~ student_t(3,0,1); //prior on sd of site effects
  sdyear ~ gamma(2,10); //informative prior on scale of yeareffects
  // sdyear ~ normal(0,0.3); // alternative informative prior on scale of yeareffects - 99% of prior
  // // mass is for values < 0.77, suggesting that annual increases of 50% and decreases
  // // of 35% are relatively common, but 3-4 fold annual increases or decreases are unlikely
  sdbeta ~ normal(0,0.1); // prior on sd of slope parameters


  obs_raw ~ std_normal(); // ~ student_t(3,0,1);//observer effects

  ste_raw ~ std_normal();//site effects

 for(s in 1:n_strata){
  yeareffect_raw[s,] ~ std_normal();
 }

  BETA ~ normal(0,0.2);// prior on fixed effect mean GAM parameters


  STRATA ~ std_normal();// prior on fixed effect mean intercept
  eta ~ normal(0,1);// prior on first-year observer effect


  sdstrata ~ student_t(3,0,1); //prior on sd of intercept variation


   target += -0.5 * dot_self(beta_raw[node1] - beta_raw[node2]); // ICAR prior

   target += -0.5 * dot_self(strata_raw[node1] - strata_raw[node2]); // ICAR prior


if(use_likelihood){
    vector[n_train] E_m = compute_E(
      fixed_year,
      strata,
      beta,
      strat_tr,
      year_tr,
      to_vector(yeareffect),
      strat_year_idx,
      eta, first_year_tr,
      sdste, ste_raw, site_tr,
      sdobs, obs_raw, observer_tr,
      use_pois, sdnoise, noise_raw);

if(use_pois){
  count_tr ~ poisson_log(E_m); //vectorized count likelihood with log-transformation
}else{
   count_tr ~ neg_binomial_2_log(E_m,phi); //vectorized count likelihood with log-transformation

}
}

}

 generated quantities {

   array[n_strata,n_years] real<lower=0> n; //full annual indices
   array[n_strata,n_years] real<lower=0> n_slope; //just the smooth component
//   array[n_strata*calc_n2,n_years*calc_n2] real<lower=0> n2; //full annual indices calculated assuming site-effects are log-normal and the same among strata
//   array[n_strata*calc_n2,n_years*calc_n2] real<lower=0> n_slope2; //smooth component of annual indices calculated assuming site-effects are log-normal and the same among strata
   real<lower=0> retrans_noise;
   real<lower=0> retrans_obs;
   real<lower=0> retrans_ste;
   vector[n_counts*calc_log_lik] log_lik; // alternative value to track the observervation level log-likelihood
   vector[n_test*calc_CV] log_lik_cv; // alternative value to track the log-likelihood of the coutns in the test dataset
   real adj;

   vector[n_train*predict_counts] E; // this adjusts the size of E (length = 0 if predict_counts == 0)
  if(predict_counts){
    E = compute_E(
      fixed_year,
      strata,
      beta,
      strat_tr,
      year_tr,
      to_vector(yeareffect),
      strat_year_idx,
      eta, first_year_tr,
      sdste, ste_raw, site_tr,
      sdobs, obs_raw, observer_tr,
      use_pois, sdnoise, noise_raw);

    }

  if(calc_log_lik){
  // potentially useful for estimating loo-diagnostics, such as looic
     vector[n_train] E_ll = compute_E(
      fixed_year,
      strata,
      beta,
      strat_tr,
      year_tr,
      to_vector(yeareffect),
      strat_year_idx,
      eta, first_year_tr,
      sdste, ste_raw, site_tr,
      sdobs, obs_raw, observer_tr,
      use_pois, sdnoise, noise_raw);


  if(use_pois){
  for(i in 1:n_train){
   log_lik[i] = poisson_log_lpmf(count_tr[i] | E_ll[i]);
   }
  }else{
   for(i in 1:n_train){
   log_lik[i] = neg_binomial_2_log_lpmf(count_tr[i] | E_ll[i] , phi);
   }
  }
  }

  if(calc_CV){
    for(i in 1:n_test){

    real noise;
    real obs = sdobs*obs_raw[observer_te[i]];
    real ste = sdste*ste_raw[site_te[i]]; // site intercepts

   if(use_pois){
      if(heavy_tailed){
        if(calc_nu){
    noise = student_t_rng(nu,0,sdnoise);
        }else{
    noise = student_t_rng(3,0,sdnoise);
        }
      }else{
    noise = normal_rng(0,sdnoise);
      }


   log_lik_cv[i] = poisson_log_lpmf(count_te[i] | beta[strat_te[i]]*(year_te[i] - fixed_year) + strata[strat_te[i]] + yeareffect[strat_te[i],year_te[i]] + eta*first_year_te[i] + ste + obs + noise);

   }else{
     noise = 0;
  log_lik_cv[i] = neg_binomial_2_log_lpmf(count_te[i] | beta[strat_te[i]]*(year_te[i] - fixed_year) + strata[strat_te[i]] + yeareffect[strat_te[i],year_te[i]] + eta*first_year_te[i] + ste + obs + noise, phi);

   }

  }

  }

  if(use_pois){
  if(heavy_tailed){
      if(calc_nu){
         adj = (1.422*(nu^0.906))/(1+(1.422*(nu^0.906)));
        }else{
         adj = (1.422*(3^0.906))/(1+(1.422*(3^0.906)));
        }
    }else{
      adj = 1;
    }
     retrans_noise = 0.5*(sdnoise/adj)^2;
}else{
  adj = 1;
  retrans_noise = 0;
}

retrans_obs = 0.5*(sdobs^2);
retrans_ste = 0.5*(sdste^2);

// Annual indices of abundance - strata-level annual predicted counts


for(y in 1:n_years){

      for(s in 1:n_strata){

  array[n_obs_sites_strata[s]] real n_t;
  array[n_obs_sites_strata[s]] real n_slope_t;
  real retrans_yr = 0.5*(sdyear[s]^2);

        for(t in 1:n_obs_sites_strata[s]){

  real ste = sdste*ste_raw[ste_mat[s,t]]; // site intercepts
  real obs;
  if(obs_type > 0){
   obs = sdobs*obs_raw[obs_mat[s,t]]; // observer intercepts
  }else{
     obs = retrans_obs;
    }



      n_t[t] = exp(strata[s] + beta[s]*(y-fixed_year) + yeareffect[s,y] + retrans_noise + ste + obs);
      n_slope_t[t] = exp(strata[s] + beta[s]*(y-fixed_year) + retrans_yr + retrans_noise + ste + obs);
        }
        n[s,y] = non_zero_weight[s] * mean(n_t);//mean of exponentiated predictions across sites in a stratum
        n_slope[s,y] = non_zero_weight[s] * mean(n_slope_t);//mean of exponentiated predictions across sites in a stratum
        //using the mean of hte exponentiated values, instead of including the log-normal
        // retransformation factor (0.5*sdste^2), because this retransformation makes 2 questionable assumptions:
          // 1 - assumes that sdste is equal among all strata
          // 2 - assumes that the distribution of site-effects is normal
        // As a result, these annual indices reflect predictions of mean annual abundance within strata of the routes that are included in the stratum
        // if(calc_n2){
        // n2[s,y] = non_zero_weight[s] * exp(strata + beta[s]*(y-fixed_year) + retrans_ste + yeareffect[s,y] + retrans_noise + retrans_obs);//mean of exponentiated predictions across sites in a stratum
        // n_slope2[s,y] = non_zero_weight[s] * exp(strata + beta[s]*(y-fixed_year) + retrans_ste + retrans_yr + retrans_noise + retrans_obs);//mean of exponentiated predictions across sites in a stratum
        // }

    }
  }



 }

