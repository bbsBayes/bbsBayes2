// This is a Stan implementation of the first difference model that shares information among strata on the annual differences
// Spatial

// This is an elaboration of the model used in Link and Sauer
//


// This is an elaboration of the model used in Link and Sauer
// function compute_E allows for efficient vectorization of the likelihood
// without saving n_counts*4 parameters (E, ste_)

functions {
  vector compute_E(
      vector strata, array[] int strat_tr,
      vector yeareffect_flat, array[] int strat_year_idx,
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
  int<lower=1> fixed_year; //middle year of the time-series scaled to ~(n_years/2)
  int<lower=1> n_years_m1; // n_years-1
  int<lower=0,upper=1> use_likelihood; // if set to 0, then generates predictions from the priors
  int<lower=0,upper=1> predict_counts; // if set to 1, then generates predictions for each observation

  array[n_counts] int<lower=0> count;              // count observations
  array[n_counts] int<lower=1> strat;               // strata indicators
  array[n_counts] int<lower=1> year; // year index
  array[n_counts] int<lower=1> site; // site index
  array[n_counts] int<lower=0> first_year; // first year index
  array[n_counts] int<lower=1> observer;              // observer indicators
  array[n_years] int<lower=0> y_2020; //indicators for 2020 = 0 and 2021 = 0, equals 1 for all other years
  int<lower=1> n_observers;// number of observers


  // extra data to support the first-difference time-series implementation, which is centered at the mid-year of the available time
  // data to center the abundance estimate
  int n_Iy1; //indexing vector dimension - number of years before fixed_year
  int n_Iy2; //indexing vector dimension - number of years after fixed_year
  array[n_Iy1] int Iy1;//indexing vector - indices of years before fixed_year
  array[n_Iy2] int Iy2;//indexing vector - indices of years after fixed_year
  // a vector of zeros to fill fixed beta values for fixed_year
  vector[n_strata] zero_betas;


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

  sum_to_zero_vector[n_strata] strata_raw;
  real STRATA;

  real eta; //first-year effect

  sum_to_zero_vector[n_observers] obs_raw;    // observer effects
  sum_to_zero_vector[n_sites] ste_raw;   // site (route) effects
  real<lower=0> sdnoise;    // sd of over-dispersion, if use_pois == 1
  real<lower=0> sdobs;    // sd of observer effects
  real<lower=0> sdste;    // sd of site (route) effects
  real<lower=0> sdstrata;    // sd of intercepts among strata
  real<lower=3> nu; // df of t-distribution, if calc_nu == 1, > 3 so that it has a finite mean, variance, kurtosis

  real<lower=0> sdbeta;    // sd of annual changes among strata
  real<lower=0> sdBETA;    // sd of overall annual changes

  vector[n_years_m1] BETA_raw;//_hyperparameter of overall annual difference values - n_years-1
  array[n_years_m1] sum_to_zero_vector[n_strata] beta_raw; // strata level differences
  real BETA_raw_2020;
  real<lower=0,upper=1> p_2020; // random proportion of 2-year change that took place in the first year
  sum_to_zero_vector[n_strata] beta_raw_2020;

}

transformed parameters {
  matrix[n_strata,n_years_m1] beta;         // strata-level mean differences (0-centered deviation from continental mean BETA)
  matrix[n_strata,n_years] yeareffect;  // matrix of estimated annual values of trajectory
  vector[n_years_m1] BETA; // annual estimates of continental mean differences (n_years - 1, because middle year is fixed at 0)
  vector[n_years] YearEffect;
  vector[n_strata] strata;
  real<lower=0> phi; //transformed sdnoise if use_pois == 0 (and therefore Negative Binomial)
  real BETA_2020;
  vector[n_strata] beta_2020;
  real<lower=0> sdbeta_scaled = sdbeta/sqrt(scaling_factor);
  real<lower=0> sdstrata_scaled = sdstrata/sqrt(scaling_factor);

  if(use_pois){
    phi = 0;
  }else{
    phi = inv_square(sdnoise); //as recommended to avoid prior that places most prior mass at very high overdispersion by https://github.com/stan-dev/stan/wiki/Prior-Choice-Recommendations
  }

// Time series
  BETA = sdBETA * BETA_raw;
  // change values for the two-year span between 2019 and 2021
 // BBS was cancelled in 2020, so there are no data
  BETA_2020 = sdBETA * BETA_raw_2020;
  beta_2020 = (sdbeta_scaled) * beta_raw_2020;



  yeareffect[,fixed_year] = zero_betas; //fixed at zero
  YearEffect[fixed_year] = 0; //fixed at zero

// first half of time-series - runs backwards from fixed_year
  for(t in Iy1){

  if(y_2020[t]){ // all years not equal to 2020 or 2019
    beta[,t] = (sdbeta_scaled * beta_raw[t,]) + BETA[t];
    YearEffect[t] = YearEffect[t+1] - BETA[t]; // hyperparameter trajectory interesting to monitor but no direct inference

  }else{ // years 2020 and 2019 (so differences from 2021-2020 and 2020-2019)
    if(y_2020[t+1]){ // will only be positive in 2020 negative in 2019 allows splitting based on p_2020
    beta[,t] = beta_2020*p_2020 + BETA_2020*p_2020; // in 2019 and 2020, difference values represent 2-year change
    YearEffect[t] = YearEffect[t+1] - BETA_2020*p_2020; // hyperparameter trajectory interesting to monitor but no direct inference
    }else{
    beta[,t] = beta_2020*(1-p_2020) + BETA_2020*(1-p_2020); // in 2019 and 2020, difference values represent 2-year change
    YearEffect[t] = YearEffect[t+1] - BETA_2020*(1-p_2020); // hyperparameter trajectory interesting to monitor but no direct inference
    }
  }
    yeareffect[,t] = yeareffect[,t+1] - beta[,t];
  }

// second half of time-series - runs forwards from fixed_year
   for(t in Iy2){

   if(y_2020[t]){ // all years not equal to 2020 or 2021
    beta[,t-1] = (sdbeta_scaled * beta_raw[t-1,]) + BETA[t-1];//
    YearEffect[t] = YearEffect[t-1] + BETA[t-1];

      }else{ // for years 2020 and 2021 (so differences from 2019-2020 and 2020-2021)
    if(y_2020[t-1]){// will only be positive in 2020 negative in 2021 allows splitting based on p_2020
    beta[,t-1] = beta_2020*p_2020  + BETA_2020*p_2020 ; // in 2020 strata-parameters forced to 0
    YearEffect[t] = YearEffect[t-1] + BETA_2020*p_2020 ; // hyperparameter trajectory interesting to monitor but no direct inference

      }else{
      beta[,t-1] = beta_2020*(1-p_2020)  + BETA_2020*(1-p_2020) ; // in 2020 strata-parameters forced to 0
    YearEffect[t] = YearEffect[t-1] + BETA_2020*(1-p_2020) ; // hyperparameter trajectory interesting to monitor but no direct inference

       }
 }
    yeareffect[,t] = yeareffect[,t-1] + beta[,t-1];
  }

   strata = (sdstrata_scaled*strata_raw) + STRATA;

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
  sdbeta ~ student_t(3,0,0.2); // prior on sd of differences among strata
  sdBETA ~ student_t(3,0,0.1); // prior on sd of mean hyperparameter differences


  obs_raw ~ std_normal(); // ~ student_t(3,0,1);//observer effects

  ste_raw ~ std_normal();//site effects

  BETA_raw ~ std_normal();// prior on fixed effect mean intercept

  STRATA ~ std_normal();// prior on fixed effect mean intercept
  eta ~ std_normal();// prior on first-year observer effect


  sdstrata ~ student_t(3,0,1); //prior on sd of intercept variation

  p_2020 ~ beta(1,1); // proportion of 2-year change that took place in the first year
  target += -0.5 * dot_self(beta_raw_2020[node1] - beta_raw_2020[node2]); // ICAR prior

  BETA_raw_2020 ~ std_normal(); // overall mean difference between 2019 and 2021

for(t in Iy1){
  if(y_2020[t]){ // all years not equal to 2020
    target += -0.5 * dot_self(beta_raw[t,node1] - beta_raw[t,node2]); // ICAR prior
  }else{ //if year is on either side of 2020 - no spatial variance because there are no BBS observations in 2020
// //These values are currently meaningless because they are not included in the likelihood
// // for years with y_2020[t] == 1, these values are ignored in favour of the values
// // from gamma_2020 + GAMMA_2020
      beta_raw[t,] ~ std_normal(); //random values but ignored in likelihood and calculation of beta[s,t] values
//
//   }
}
}

for(t in Iy2){
  if(y_2020[t]){ // all years not equal to 2020
    target += -0.5 * dot_self(beta_raw[t-1,node1] - beta_raw[t-1,node2]); // ICAR prior
  }else{ //if year is on either side of 2020 - no spatial variance because there are no BBS observations in 2020
// //These values are currently meaningless because they are not included in the likelihood
// // for years with y_2020[t] == 1, these values are ignored in favour of the values
// // from gamma_2020 + GAMMA_2020
      beta_raw[t-1,] ~ std_normal(); //random values but ignored in likelihood and calculation of beta[s,t] values
//
//   }

}
}


   target += -0.5 * dot_self(strata_raw[node1] - strata_raw[node2]); // ICAR prior

if(use_likelihood){
    vector[n_train] E_m = compute_E(
      strata, strat_tr, to_vector(yeareffect), strat_year_idx,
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
//   array[n_strata*calc_n2,n_years*calc_n2] real<lower=0> n2; //full annual indices calculated assuming site-effects are log-normal and the same among strata
//   array[n_strata*calc_n2,n_years*calc_n2] real<lower=0> n_slope2; //smooth component of annual indices calculated assuming site-effects are log-normal and the same among strata
   real<lower=0> retrans_noise;
   real<lower=0> retrans_obs;
   real<lower=0> retrans_ste;
   vector<lower=0>[n_years] Hyper_N; // hyperparameter mean survey-wide population trajectory - only for the first difference model
   vector[n_counts*calc_log_lik] log_lik; // alternative value to track the observervation level log-likelihood
   vector[n_test*calc_CV] log_lik_cv; // alternative value to track the log-likelihood of the coutns in the test dataset
   real adj;

  vector[n_train*predict_counts] E; // this adjusts the size of E (length = 0 if predict_counts == 0)
  if(predict_counts){
      E = compute_E(
        strata, strat_tr, to_vector(yeareffect), strat_year_idx,
        eta, first_year_tr,
        sdste, ste_raw, site_tr,
        sdobs, obs_raw, observer_tr,
        use_pois, sdnoise, noise_raw);
  }

  if(calc_log_lik){
  // potentially useful for estimating loo-diagnostics, such as looic
      vector[n_train] E_ll = compute_E(
        strata, strat_tr, to_vector(yeareffect), strat_year_idx,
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


   log_lik_cv[i] = poisson_log_lpmf(count_te[i] | strata[strat_te[i]] + yeareffect[strat_te[i],year_te[i]] + eta*first_year_te[i] + ste + obs + noise);

   }else{
     noise = 0;
  log_lik_cv[i] = neg_binomial_2_log_lpmf(count_te[i] | strata[strat_te[i]] + yeareffect[strat_te[i],year_te[i]] + eta*first_year_te[i] + ste + obs + noise, phi);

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

        for(t in 1:n_obs_sites_strata[s]){

  real ste = sdste*ste_raw[ste_mat[s,t]]; // site intercepts
  real obs;
  if(obs_type > 0){
   obs = sdobs*obs_raw[obs_mat[s,t]]; // observer intercepts
  }else{
     obs = retrans_obs;
    }


      n_t[t] = exp(strata[s] + yeareffect[s,y] + retrans_noise + ste + obs);
        }
        n[s,y] = non_zero_weight[s] * mean(n_t);//mean of exponentiated predictions across sites in a stratum
        //using the mean of hte exponentiated values, instead of including the log-normal
        // retransformation factor (0.5*sdste^2), because this retransformation makes 2 questionable assumptions:
          // 1 - assumes that sdste is equal among all strata
          // 2 - assumes that the distribution of site-effects is normal
        // As a result, these annual indices reflect predictions of mean annual abundance within strata of the routes that are included in the stratum
        // if(calc_n2){
        // n2[s,y] = non_zero_weight[s] * exp(strata + yeareffect[s,y] + retrans_noise + retrans_ste + retrans_obs);//mean of exponentiated predictions across sites in a stratum
        // }
      Hyper_N[y] = exp(STRATA + YearEffect[y] + retrans_noise + retrans_obs + retrans_ste);

    }
  }



 }

