PROGRAMMING ASSIGNMENT 4 - FILL-IN TEMPLATE

Open assignment4_template.tex in Overleaf or a local LaTeX editor.
Compile with pdfLaTeX (or Tectonic). Derivations and MATLAB code are supplied. Replace the remaining blue
prompts with your own numerical results, captions, and observations. The initial template compiles without external figures or code.

To include your own files automatically, use these relative paths:
  code/backeuler.m
  code/assignment4_commands.m
  code/rk4.m
  figures/rk4_comparison.pdf
  figures/backward_euler_comparison.pdf
  logs/newton_N1.txt
  logs/newton_N5.txt
  logs/newton_N10.txt

You can instead paste code/output into lstlisting environments and change
figure filenames directly in the .tex source. Compile the .tex source to
generate a PDF preview. When uploading to Overleaf, preserve the subfolders.

ASSIGNMENT REQUIREMENTS (paraphrased from the supplied two-page PDF)

1. Derive Newton's iteration for each backward Euler step. Start from the
   previous time-step value and express the iteration using f_y. Include
   the mathematics in the report even if the code works.

2. Implement backeuler.m with the specified interface:
   function [t,w] = backeuler(f, dfdy, a, b, alpha, N, maxiter, tol)
   Use Newton's method at each time step, check the tolerance between
   successive iterates, print Newton updates at every time step, and raise
   an error if the iteration limit is exhausted without convergence.
   Run the supplied comparison with RK4 for f(t,y) = -y*sin(y), using
   [a,b]=[0,3], alpha=1, N=20, maxiter=20, tol=1e-12. Check that the curves
   are close and move closer with larger N.
   EXCLUDE this preliminary verification test from the report.

3. Use y' = y^2(1-y), t in [0,2000], y(0)=0.9.
   (a) Predict the RK4 step count using lambda approximately -1 and the
       real-axis stability boundary h*lambda = -2.7853.
   (b) Run RK4 with approximately 10% fewer and 10% more steps than your
       prediction. Include the solution plot and check y(2000) near 1.
   (c) Prove backward Euler is A-stable and explain the implication for
       the number of steps needed for stability.
   (d) Run backward Euler with N=1,5,10; maxiter=20; tol=1e-12.
       Include solution plots and Newton convergence output for all runs.
       Discuss whether the method appears stable.

REPORT CONTENTS
- Answers and mathematical reasoning for the assigned questions.
- MATLAB codes and the commands used to run the reported experiments.
- Plots for 3(b) and 3(d).
- Newton convergence output for 3(d).

TEMPLATE CHOICES, NOT ADDITIONAL ASSIGNMENT REQUIREMENTS
The summary tables, filenames, appendix organization, and placeholder
captions are conveniences. The PDF does not specify a page count, due
date, submission file format, or AI policy. Follow any separate course
instructions. Derivations and code are supplied; numerical results, plots, logs, and
observations remain for you to add.

RUNNING THE CODE
1. Run code/verify_backeuler.m in MATLAB for the private verification.
   This test is deliberately excluded from the report.
2. Run code/assignment4_commands.m. It saves figures, Newton logs, and
   experiment_data.mat beside the template. It uses the provided rk4.m.
3. Fill the tables and observations using your actual output.
4. Recompile the LaTeX source to include the saved plots and logs.

The derivations include the general Newton update, the RK4 prediction,
the A-stability proof, and the combustion-specific update. The convergence
order discussion is background, not an additional assignment requirement.
The solvers are for scalar ODEs.

MATLAB/Octave was unavailable during authoring, so the MATLAB code has not
been executed here. Run the supplied verification test first. No numerical
results or observations have been fabricated.
